import Foundation
import Testing
@testable import Rune

/// `El.testId` and `App.testIdAttribute` across `ElementInfo`, `--tree` JSON, and `--html` export
/// (upstream 320e59160, `runtime/web/a11y/test_id_tests.rs`). The web mirror and focused-proxy
/// cases of that file belong to the web host (S4).
@Suite
struct Sync3355RuntimeA11yTestIdTests {

    @Test func elTestIdStaysColdWhenEmptyAndClearsWhenReset() {
        let plain: El<Void> = el()
        #expect(plain._cold == nil, "plain el should not allocate cold storage")

        let empty: El<Void> = el().testId("")
        #expect(empty._cold == nil, "empty testId should not allocate cold storage")

        let set: El<Void> = el().testId("row-item")
        #expect(set._cold?.a11yTestId == "row-item")
        #expect(set.a11yTestId == "row-item")

        let cleared = set.testId("")
        #expect(cleared._cold?.a11yTestId == nil)
        #expect(cleared.a11yTestId == nil)
        // Clearing a copy does not disturb the original (copy-on-write cold storage).
        #expect(set.a11yTestId == "row-item")
    }

    @Test func appTestIdAttributeValidatesNormalizesAndRejectsUnsafeNames() {
        #expect(TestIdAttribute.defaultName == "data-testid")
        let valid: [(String, String)] = [
            ("data-testid", "data-testid"),
            ("data-qa", "data-qa"),
            ("data-test-id", "data-test-id"),
            ("data_e2e_1", "data_e2e_1"),
            ("data-TestId", "data-testid"),
            ("QA-ID", "qa-id"),
            ("test-id", "test-id"),
            ("one-testid", "one-testid"),
        ]
        for (input, want) in valid {
            #expect(TestIdAttribute.normalize(input) == want, "expected valid attribute for \(input)")
        }
        let invalid = [
            "", " ", " data-qa", "data-qa ", "data qa", "123-id", "-data-qa", "_data_qa",
            "data.qa", "data:qa", "data-qa=1", "data-qa\"x", "data<qa>",
            "onclick", "ONLOAD", "onmouseover", "aria-label", "ARIA-HIDDEN",
            "data-rune-a11y", "data-rune-static",
            "id", "ID", "class", "style", "role", "href", "src", "tabindex", "type", "name",
            "value", "dir", "lang",
        ]
        for attr in invalid {
            #expect(TestIdAttribute.normalize(attr) == nil, "expected invalid/reserved attribute \(attr) to be rejected")
        }

        func make(_ attr: String?) -> Runtime<Void> {
            var app = App<Void>(title: "Test", size: Vec2(320, 200), state: ()) { _, _ in el().testId("root") }
            if let attr { app = app.testIdAttribute(attr) }
            return app.headlessRuntime(size: Vec2(320, 200))
        }
        #expect(make(nil).testIdAttribute == "data-testid")
        #expect(make("data-QA").testIdAttribute == "data-qa")
        #expect(make("onclick").testIdAttribute == "data-testid")
        #expect(make("bad attr!").testIdAttribute == "data-testid")

        let rt = Runtime<Void>(state: (), viewport: Vec2(320, 200)) { _, _ in el() }
        rt.setTestIdAttribute("data-e2e")
        #expect(rt.testIdAttribute == "data-e2e")
        rt.setTestIdAttribute(nil)
        #expect(rt.testIdAttribute == "data-testid")
    }

    @Test func elementInfoAndTreeJSONReportTestIdAndAllowDuplicates() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(320, 240)) { _, _ in
            col()
                .size(320, 240)
                .testId("list-pane")
                .child(row().key("r0").testId("row").size(200, 24).child(text("Alpha").testId("row-label")))
                .child(row().key("r1").testId("row").size(200, 24).child(text("Beta").testId("row-label")))
                .child(row().key("r2").size(200, 24).child(text("Untagged")))
        }
        _ = rt.frame(at: 0)

        let els = rt.elements()
        let rows = els.filter { $0.testId == "row" }
        #expect(rows.count == 2, "duplicate testId values must all be reported in ElementInfo")
        #expect(rows.first?.key == "r0")
        #expect(rows.last?.key == "r1")
        #expect(els.first { $0.key == "r2" }?.testId == nil)
        #expect(els.filter { $0.testId == "row-label" }.count == 2)

        let tree = rt.treeJSON()
        let treeEls = try #require(tree["elements"] as? [[String: Any]])
        let treeRows = treeEls.filter { ($0["testId"] as? String) == "row" }
        #expect(treeRows.count == 2, "duplicate testId entries in --tree JSON")
        #expect(treeRows.first?["key"] as? String == "r0")
        #expect(treeRows.last?["key"] as? String == "r1")
        let untagged = try #require(treeEls.first { ($0["key"] as? String) == "r2" })
        #expect(untagged["testId"] == nil, "elements without testId omit testId in --tree JSON")
    }

    @Test func elementInfoReportsTestIdOnTheNativeRenderPath() {
        let rt = Runtime<Void>(state: (), viewport: Vec2(200, 100)) { _, _ in
            col().size(200, 100).child(row().key("only").testId("solo").size(100, 20))
        }
        _ = rt.renderFrame(at: 0)
        #expect(rt.element(byKey: "only")?.testId == "solo")
        #expect(rt.elements().first { $0.key == "only" }?.testId == "solo")
    }

    @Test func accessibilitySnapshotCarriesTestIdAndKeepsTestIdContainers() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(320, 240)) { _, _ in
            col()
                .size(320, 240)
                .child(col().testId("pane-wrap").size(200, 100).child(el().key("btn").label("Go").size(40, 20).onClick { (_: inout Void) in }))
                .child(el().a11yHidden().testId("hidden-id").size(20, 20))
        }
        _ = rt.frame(at: 0)
        let tree = rt.accessibilitySnapshot()
        func all(_ n: AccessibilityNode) -> [AccessibilityNode] { [n] + n.children.flatMap(all) }
        let nodes = all(tree)
        let pane = try #require(nodes.first { $0.testId == "pane-wrap" }, "unkeyed testId container stays in the tree")
        #expect(pane.role == .group)
        #expect(pane.children.contains { $0.id == "btn" })
        #expect(!nodes.contains { $0.testId == "hidden-id" })
        let json = AccessibilityDump.jsonString(from: tree)
        #expect(json.contains("\"testId\":\"pane-wrap\"") || json.contains("\"testId\" : \"pane-wrap\""), "dump writes testId: \(json)")
        #expect(!json.contains("hidden-id"))
    }

    private static func hasTestId(_ json: String, _ id: String) -> Bool {
        json.contains("\"testId\":\"\(id)\"") || json.contains("\"testId\" : \"\(id)\"")
    }

    /// Web mirror projection carries `testId` on mirrored nodes, plain containers and repeated rows,
    /// and prunes hidden ones (`web_mirror_emits_test_id_on_mirrored_nodes_plain_div_containers_and_unmerged_text`).
    @Test func webMirrorProjectionEmitsTestIdOnMirroredNodesAndPlainContainers() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(480, 480)) { _, _ in
            col()
                .size(480, 480)
                .gap(4)
                .child(
                    col().key("pane").testId("pane-wrap")
                        .child(row().key("row-a").testId("list-row").size(200, 28)
                            .child(el().key("btn-a").role(.button).label("Open A").testId("open-btn").size(80, 24).onClick { (_: inout Void) in }))
                        .child(row().key("row-b").testId("list-row").size(200, 28)
                            .child(el().key("btn-b").role(.button).label("Open B").testId("open-btn").size(80, 24).onClick { (_: inout Void) in }))
                )
                .child(el().key("spin").testId("loading-spinner").size(24, 24))
                .child(row().key("nav").role(.navigation).testId("top-nav")
                    .child(el().key("lnk").href("/about").testId("about-link").size(60, 24).child(text("About"))))
                .child(text("Heading").key("h2").role(.heading).level(2).testId("section-heading"))
                .child(el().key("icon-btn").role(.button).testId("close-icon").size(24, 24).onClick { (_: inout Void) in })
                .child(el().key("hid").a11yHidden().testId("must-not-appear").size(40, 20))
        }
        let mirror = WebAccessibilityProjection()
        mirror.enablePatches()
        _ = rt.frame(at: 0)
        let data = try #require(mirror.update(rt))
        let json = String(decoding: data, as: UTF8.self)
        for id in ["pane-wrap", "list-row", "open-btn", "loading-spinner", "top-nav", "about-link", "section-heading", "close-icon"] {
            #expect(Self.hasTestId(json, id), "\(id) in web mirror: \(json)")
        }
        #expect(json.components(separatedBy: "list-row").count - 1 >= 2, "both repeated rows carry their testId")
        #expect(!json.contains("must-not-appear"))
    }

    /// Incremental web mirror patches re-send a node whose `testId` changes
    /// (`web_mirror_patch_updates_and_removes_test_id`).
    @Test func webMirrorPatchUpdatesTestId() throws {
        struct S { var tag: String? = "first" }
        let rt = Runtime<S>(state: S(), viewport: Vec2(200, 100)) { s, _ in
            var box: El<S> = col().key("box").size(120, 40).child(text("Inside").key("in"))
            if let t = s.tag { box = box.testId(t) }
            return col().size(200, 100).child(box)
        }
        let mirror = WebAccessibilityProjection()
        mirror.enablePatches()
        _ = rt.frame(at: 0)
        let p1 = String(decoding: try #require(mirror.update(rt)), as: UTF8.self)
        #expect(Self.hasTestId(p1, "first"), "initial patch: \(p1)")

        rt.update(at: 0.1) { s, _ in s.tag = "second" }
        _ = rt.frame(at: 0.1)
        let p2 = String(decoding: try #require(mirror.update(rt)), as: UTF8.self)
        #expect(Self.hasTestId(p2, "second"), "change patch: \(p2)")

        rt.update(at: 0.2) { s, _ in s.tag = nil }
        _ = rt.frame(at: 0.2)
        let p3 = mirror.update(rt).map { String(decoding: $0, as: UTF8.self) } ?? ""
        #expect(!p3.contains("\"testId\""), "cleared testId is not re-sent: \(p3)")
    }

    @Test func htmlExportWritesDefaultAndCustomTestIdAttributeAndEscapesValues() {
        func makeHTML(_ attr: String?) -> String {
            let rt = Runtime<Void>(state: (), viewport: Vec2(400, 300)) { _, _ in
                col()
                    .size(400, 300)
                    .testId("page-wrap")
                    .child(text("Title").role(.heading).level(1).testId("hero-title"))
                    .child(el().href("/docs").testId("docs-link").size(100, 24).child(text("Docs")))
                    .child(row().testId("menu-row").size(120, 24).child(text("One")))
                    .child(row().testId("menu-row").size(120, 24).child(text("Two")))
                    .child(el().testId("a\"b&<c>").size(20, 20))
                    .child(el().a11yHidden().testId("hidden-id").size(20, 20))
            }
            if let attr { rt.setTestIdAttribute(attr) }
            ToolingHTML.settle(rt)
            return HTMLPageExporter.page([(400, rt.exportHTMLNodes())]).body
        }

        let defaultHTML = makeHTML(nil)
        #expect(defaultHTML.contains(#"data-testid="page-wrap""#), "html: \(defaultHTML)")
        #expect(defaultHTML.contains(#"data-testid="hero-title""#), "html: \(defaultHTML)")
        #expect(defaultHTML.contains(#"data-testid="docs-link""#), "html: \(defaultHTML)")
        #expect(defaultHTML.components(separatedBy: #"data-testid="menu-row""#).count - 1 == 2, "duplicate testId in --html")
        #expect(defaultHTML.contains(#"data-testid="a&quot;b&amp;&lt;c&gt;""#), "escaped value in --html: \(defaultHTML)")
        #expect(!defaultHTML.contains("hidden-id"), "a11yHidden omits testId in --html: \(defaultHTML)")

        let customHTML = makeHTML("data-qa")
        #expect(customHTML.contains(#"data-qa="page-wrap""#), "custom attr in --html: \(customHTML)")
        #expect(!customHTML.contains("data-testid="), "custom attr replaces default in --html: \(customHTML)")

        let fallbackHTML = makeHTML("onclick")
        #expect(fallbackHTML.contains(#"data-testid="page-wrap""#), "invalid attr falls back to data-testid: \(fallbackHTML)")
        #expect(!fallbackHTML.contains("onclick="), "unsafe attr must never be written: \(fallbackHTML)")
    }
}
