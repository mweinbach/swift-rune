// crates/rune/src/a11y/dump_tests.rs
import Foundation
import Testing
@testable import Rune

@Suite("Accessibility tooling actions and mixed range values")
struct AccessibilityDumpParityTests {
    private typealias Object = [String: Any]

    @Test func onlyTheBrowserNeedsAnInternalAnnouncerKey() {
        let id = AccessibilityTreeState.announcerID
        var node = AccessibilityTreeState.announcerNode(.init(), holdWords: false)
        let dump = AccessibilityDump.dictionary(from: node, isRoot: false)
        #expect(dump["role"] as? String == "status")
        #expect(dump["key"] == nil)
        let browser = AccessibilityDump.dictionary(from: node, isRoot: false, forBrowser: true)
        #expect(browser["key"] as? String == id)
        node.runtimePath = "root/0"
        let authored = AccessibilityDump.dictionary(from: node, isRoot: false)
        #expect(authored["key"] as? String == id)
    }

    @Test func explicitLabelRetainsTheAuthoredRoleInTheDump() throws {
        let runtime = Runtime(state: (), viewport: Vec2(240, 80)) { _, _ in
            col().child(text("Required").key("error").role("label"))
                .child(text("Plain").key("plain"))
        }
        runtime.frame(at: 0)
        let dump = AccessibilityDump.dictionary(from: runtime.accessibilityTree())
        let label = try #require(find("error", in: dump))
        #expect(label["role"] as? String == "label")
        let plain = try #require(find("plain", in: dump))
        #expect(plain["role"] as? String == "text")
    }

    private func find(_ key: String, in tree: Object) -> Object? {
        if tree["key"] as? String == key { return tree }
        for child in tree["children"] as? [Object] ?? [] {
            if let found = find(key, in: child) { return found }
        }
        return nil
    }

    @Test func allEmittedActionsHaveOneCanonicalNameAndOrderingInTooling() throws {
        struct State { var field = TextEdit("Ada") }
        let runtime = Runtime<State>(state: State(), viewport: Vec2(400, 500), pixelScale: 1) { _, _ in
            let command: El<State> = row().key("btn").role(.button).focusable()
                .onPress { _ in }.onSecondaryPress { _, _, _ in }
                .a11yAction("pin", label: "Pin") { _, _ in }.child(text("Action"))
            let slider: El<State> = el().key("slider").role(.slider).label("Volume")
                .rangeValue(5, min: 0, max: 10).rangeStep(1).size(100, 12).onStep { _, _, _ in }
            let scroll: El<State> = col().key("scroller").size(120, 80).scrollXY()
                .child(col().size(400, 300).child(text("Inside").key("inside")))
            return col().wFull().gap(4).child(command)
                .child(row().key("closed").role(.button).expanded(false).onPress { _ in }.child(text("Closed")))
                .child(row().key("open").role(.button).expanded(true).onPress { _ in }.child(text("Open")))
                .child(slider).child(textInput(key: "field", \State.field).label("Name").w(160))
                .child(scroll)
        }
        _ = runtime.frame(at: 0)
        let table = AccessibilityDump.canonicalActions
        #expect(table.count == 17 && Set(table).count == table.count)
        let tree = try #require(runtime.treeJSON()["accessibility"] as? Object)
        var seen = Set<String>()
        func visit(_ node: Object) {
            let actions = node["actions"] as? [String] ?? []
            #expect(actions == table.filter(actions.contains))
            seen.formUnion(actions)
            for child in node["children"] as? [Object] ?? [] { visit(child) }
        }
        visit(tree)
        #expect(seen == Set(table))
        let button = try #require(find("btn", in: tree))
        #expect(button["actions"] as? [String] == ["click", "focus", "context-menu", "custom-action"])
        let swift = try #require(JSONSerialization.jsonObject(with: Data(runtime.accessibilityJSON().utf8)) as? Object)
        let direct = try #require(find("btn", in: swift)?["actions"] as? [String])
        #expect(direct.contains("press") && !direct.contains("click"))
    }

    @Test func unavailableNumberRetainsTextAndStepAndCanBecomeNumeric() throws {
        let runtime = Runtime<Double>(state: .nan, viewport: Vec2(240, 80), pixelScale: 1) { value, _ in
            col().size(240, 80).child(
                el().key("opacity").role(.slider).label("Opacity").focusable().size(160, 24)
                    .rangeValue(value, min: 0, max: 100).rangeStep(5)
                    .a11yValue(value.isFinite ? "\(Int(value))%" : "Mixed")
                    .onStep { _, _, _ in }.onSetValue { s, v, _ in s = v }
            )
        }
        func slider() throws -> Object {
            let json = try runtime.treeJSONData()
            let tree = try #require(JSONSerialization.jsonObject(with: json) as? Object)
            let root = try #require(tree["accessibility"] as? Object)
            return try #require(find("opacity", in: root))
        }
        for (i, value) in [Double.nan, .infinity, -.infinity].enumerated() {
            if i != 0 { runtime.update { state, _ in state = value } }
            _ = runtime.frame(at: Double(i) / 60)
            let item = try slider()
            #expect(item["value"] as? String == "Mixed")
            let range = try #require(item["range"] as? [Any])
            #expect(range.first is NSNull)
            #expect(range.dropFirst().compactMap { $0 as? Double } == [0, 100, 5])
            let actions = try #require(item["actions"] as? [String])
            #expect(actions.contains("increment") && actions.contains("decrement") && actions.contains("set-value"))
        }
        runtime.update { state, _ in state = 45 }
        _ = runtime.frame(at: 3.0 / 60)
        let item = try slider()
        #expect(item["range"] as? [Double] == [45, 0, 100, 5])
        #expect(item["value"] as? String == "45%")
    }
}
