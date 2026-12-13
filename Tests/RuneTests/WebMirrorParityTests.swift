// crates/rune/src/runtime/web/a11y/tree/mirror.rs
import Foundation
import Testing
@testable import Rune

@Suite("Browser mirror metadata and mounted relations", .serialized)
@MainActor
struct WebMirrorParityTests {
    typealias Object = [String: Any]

    private func packet(_ data: Data?) throws -> Object {
        let bytes = try #require(data)
        return try #require(JSONSerialization.jsonObject(with: bytes) as? Object)
    }

    private func find(_ key: String, in node: Object) -> Object? {
        if (node["key"] as? String)?.utf8.elementsEqual(key.utf8) == true { return node }
        if let root = node["root"] as? Object { return find(key, in: root) }
        for child in (node["children"] as? [Object]) ?? (node["nodes"] as? [Object]) ?? [] {
            if let found = find(key, in: child) { return found }
        }
        return nil
    }

    private func native(_ key: String, in node: AccessibilityNode) -> AccessibilityNode? {
        if node.id == key { return node }
        for child in node.children {
            if let found = native(key, in: child) { return found }
        }
        return nil
    }

    @Test func implicitPortalControlsAreDistinctFromAuthoredOwnership() throws {
        let rt = Runtime(state: true) { open, _ in
            var trigger: El<Bool> = el().key("open").role(.button).label("Open").size(70, 30)
                .controls("first").owns("summary")
            if open {
                let content: El<Bool> = col().role(.presentation).size(120, 120).children([
                    el().key("first").role(.button).label("First").size(80, 28),
                    el().key("hidden").role(.button).a11yHidden().size(80, 28),
                    el().key("other").role(.listbox).label("Other").size(110, 60),
                ])
                trigger = trigger.portal("panel", content)
            }
            return col().key("root").sizeFull()
                .child(trigger)
                .child(text("Summary").key("summary"))
                .child(el().key("surface").overlayTarget("panel").size(200, 160))
        }
        _ = rt.renderFrame(at: 0)
        let mirror = WebAccessibilityProjection()
        mirror.enablePatches()
        let before = try #require(native("open", in: rt.accessibilitySnapshot()))
        #expect(before.owns == ["summary", "first", "other"])
        let packet0 = try packet(mirror.update(rt))
        let open = try #require(find("open", in: packet0))
        #expect(open["controls"] as? [String] == ["first", "other"])
        #expect(open["owns"] as? [String] == ["summary"])
        let again = try #require(native("open", in: rt.accessibilitySnapshot()))
        #expect(again.owns == before.owns)
        #expect(again.controls == before.controls)
        rt.update { state, tx in state = false; tx.instant() }
        _ = rt.renderFrame(at: 0.1)
        let packet1 = try packet(mirror.update(rt))
        let closed = try #require(find("open", in: packet1))
        #expect(closed["controls"] == nil)
        #expect(closed["owns"] as? [String] == ["summary"])
    }

    @Test func orderedListsKeepStartAndDoNotInheritItemPosition() throws {
        let rt = Runtime(state: UInt64(4)) { start, _ in
            col().key("steps").role(.list).listStart(start).sizeFull()
                .child(el().key("step").role(.listItem).label("Mix").positionInSet(4, size: 7).size(100, 40))
                .child(el().key("note").role(.heading).label("Tools").positionInSet(9, size: 10).size(100, 40))
        }
        let mirror = WebAccessibilityProjection()
        mirror.enablePatches()
        _ = rt.frame(at: 0)
        let first = try packet(mirror.update(rt))
        let steps = try #require(find("steps", in: first))
        #expect(steps["ordered"] as? Bool == true)
        #expect(steps["listStart"] as? Int == 4)
        #expect(steps["setSize"] == nil)
        let step = try #require(find("step", in: first))
        #expect(step["position"] as? Int == 4)
        #expect(step["setSize"] as? Int == 7)
        let note = try #require(find("note", in: first))
        #expect(note["position"] == nil && note["setSize"] == nil)
        rt.update { value, _ in value = 1 }
        _ = rt.frame(at: 0.1)
        let update = try packet(mirror.update(rt))
        let next = try #require(find("steps", in: update))
        #expect(next["ordered"] as? Bool == true)
        #expect(next["listStart"] == nil)
    }

    @Test func secureFieldsDropLayoutAndComboMetadataWhileKeepingAccessibleName() throws {
        struct State { var secret = TextEdit("private-value") }
        let rt = Runtime(state: State()) { _, _ in
            col().sizeFull().children([
                textInput(key: "pass", \State.secret).singleLine().secure().role(.combobox).label("Passphrase")
                    .a11yValue("private-echo").hasPopup(.listbox).autoComplete(.list).orientation(.vertical)
                    .activeDescendant("item").controls("choices").owns("choices").size(180, 32),
                col().key("choices").role(.listbox).size(180, 60)
                    .child(el().key("item").role(.option).label("Entry").size(100, 20))
            ])
        }
        _ = rt.frame(at: 0)
        let data = try #require(WebAccessibilityProjection().update(rt))
        #expect(!String(decoding: data, as: UTF8.self).contains("private-"))
        let root = try packet(data)
        let input = try #require(find("pass", in: root))
        #expect(input["name"] as? String == "Passphrase")
        #expect(input["role"] as? String == "password-input")
        for key in ["value", "orientation", "hasPopup", "autoComplete", "activeDescendant", "controls", "owns"] {
            #expect(input[key] == nil, "unexpected \(key)")
        }
    }

    @Test func labelsAndDescriptionsShareNativePrecedence() throws {
        let rt = Runtime(state: ()) { _, _ in
            col().sizeFull().children([
                text("Download").key("label"), text("Choose a folder").key("detail"),
                el().key("action").role(.button).labelledBy("label").describedBy("detail")
                    .help("Save to disk").size(100, 26),
                el().key("only-help").role(.button).help("Go back").size(100, 26)
            ])
        }
        _ = rt.frame(at: 0)
        let tree = try packet(WebAccessibilityProjection().update(rt))
        let action = try #require(find("action", in: tree))
        #expect(action["name"] as? String == "Download")
        #expect(action["description"] as? String == "Choose a folder")
        let help = try #require(find("only-help", in: tree))
        #expect(help["name"] as? String == "Go back")
        #expect(help["description"] == nil)
    }

    @Test func customActionRequiresAVisibleCurrentPathAndExactName() throws {
        let rt = Runtime(state: 0) { _, _ in
            col().sizeFull().child(el().key("run").size(64, 30).label("Run").role(.button)
                .a11yAction("\u{e9}") { state, _ in state += 1 })
        }
        _ = rt.frame(at: 0)
        let target = try #require(rt.flatNodes.first(where: { $0.key == "run" }))
        func perform(_ action: String) -> Bool {
            WebAccessibilityProjection.performCustomAction(path: target.path, actionID: action, in: rt, at: 0.1)
        }
        #expect(!perform("e\u{301}"))
        #expect(perform("\u{e9}"))
        rt.nodeByPath[target.path] = rt.flatNodes.count
        #expect(!perform("\u{e9}"))
        #expect(rt.state == 1)
    }
}
