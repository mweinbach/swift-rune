import Foundation
import Testing
import Rune

/// Public snapshot fixtures for runtime/web/a11y/{mirror,automation,role_none,test_id,link}_tests.rs.
@Suite("Flat web accessibility snapshots")
struct WebAccessibilitySnapshotTests {
    private typealias Item = [String: Any]
    private struct Model {
        var edit = TextEdit("intro")
        var secret = TextEdit("top-secret")
    }

    private func items<S>(_ runtime: Runtime<S>, automation: Bool = false) throws -> [Item] {
        let json = runtime.a11yJSON(automation: automation)
        return try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [Item])
    }

    /// Captured from Runtime::a11y_json after frame(0) in anomalyco/rune
    /// 984b42e with the three views below. Compare the entire ordered wire
    /// payload, including omitted keys, parent indices and synthetic actions.
    private func compareWithRust(_ actual: [Item], _ fixture: String) throws {
        let url = try #require(Bundle.module.url(forResource: "rust-984b42e-web-a11y",
                                                  withExtension: "json", subdirectory: "Fixtures"))
        let views = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: [Item]])
        let expected = try #require(views[fixture])
        try #require(actual.count == expected.count)
        func canonical(_ item: Item) throws -> String {
            var item = item
            // DOM events use each host's own key path. These fixtures have
            // one unkeyed root and keyed descendants.
            if let path = item["p"] as? String, path.hasPrefix("/0/@") {
                item["p"] = "#0/" + path.dropFirst(4).replacingOccurrences(of: "/@", with: "/")
            }
            // Rust promotes the f32 line height to f64 when writing JSON.
            if var font = item["f"] as? [Any], font.count > 2, let height = font[2] as? NSNumber {
                font[2] = height.floatValue
                item["f"] = font
            }
            let bytes = try JSONSerialization.data(withJSONObject: item, options: .sortedKeys)
            return String(decoding: bytes, as: UTF8.self)
        }
        for index in expected.indices {
            let left = try canonical(actual[index])
            let right = try canonical(expected[index])
            #expect(left == right, "\(fixture) item \(index)")
        }
    }

    private func find(_ items: [Item], _ key: String) throws -> Item {
        try #require(items.first { ($0["p"] as? String)?.hasSuffix("/@" + key) == true })
    }

    @Test func hierarchyAndStates() throws {
        let runtime = Runtime(state: Model(), viewport: Vec2(480, 640)) { _, _ -> El<Model> in
            let tools: El<Model> = col().key("tools").role("toolbar").label("Tools").size(400, 72)
                .child(el().key("go").role("button").checked(true).testId("save-button").shortcutHint("Cmd+Enter")
                    .size(70, 24).child(text("Save")))
                .child(el().key("locked").role("checkbox").disabled().checked(false).label("Locked").size(100, 24))
                .child(el().key("switch").role("switch").checked(true).label("Airplane").size(100, 24))
            let tree: El<Model> = col().key("tree").role("tree").busy().size(400, 72)
                .child(row().key("src").role("treeitem").level(1).expanded(true).focusable().label("Sources").size(300, 24))
                .child(row().key("main").role("treeitem").level(2).focusSelected().focusable().size(300, 24)
                    .child(text("main.rs").key("title").size(90, 24))
                    .child(el().key("preview").label("Preview").role("button").size(100, 24)))
            let table: El<Model> = col().key("table").role("table").rowCount(4).columnCount(5).size(240, 36)
                .child(row().key("r1").role("row").rowIndex(1).size(180, 24)
                    .child(el().key("cell").role("cell").columnIndex(1).columnSpan(2).size(96, 24)
                        .child(text("Value").key("value").size(80, 20))))
            return col().size(480, 640).child(tools).child(tree)
                .child(el().key("vol").label("Volume").role("slider").rangeValue(25.0, min: 0, max: 100)
                    .a11yValue("25%").busy().size(120, 24))
                .child(el().key("progress").role("progressbar").label("Waiting")
                    .rangeValue(0.25, min: 0, max: 1).size(120, 24))
                .child(el().key("custom").label("Item").a11yAction("remove", label: "Remove") { _, _ in }.size(120, 24))
                .child(el().key("help").href("/docs").size(120, 24).child(text("Docs")))
                .child(table)
        }
        _ = runtime.frame(at: 0)
        let list = try items(runtime)
        try compareWithRust(list, "hierarchy")
        for (idx, item) in list.enumerated() {
            if let parent = item["a"] as? Int { #expect((0..<idx).contains(parent)) }
        }
        let save = try find(list, "go")
        #expect(save["a"] as? Int == 0)
        #expect(save["pr"] as? String == "true")
        #expect(save["ks"] as? String == "Meta+Enter")
        #expect(save["ti"] as? String == "save-button")
        #expect(save["t"] as? String == "Save")
        let locked = try find(list, "locked")
        #expect(locked["dis"] as? Bool == true)
        #expect(locked["c"] as? String == "false")
        #expect(try find(list, "switch")["c"] as? String == "true")
        #expect(try find(list, "tree")["b"] as? Bool == true)
        let file = try find(list, "main")
        #expect(file["se"] as? Bool == true)
        #expect(file["t"] as? String == "main.rs")
        #expect(file["l"] as? Int == 2)
        let action = try find(list, "preview")
        #expect(action["a"] as? Int == file["a"] as? Int)
        #expect(!list.contains { ($0["p"] as? String)?.hasSuffix("/@title") == true })
        let volume = try find(list, "vol")
        #expect(volume["rg"] as? [Double] == [0, 100, 25])
        #expect(volume["vt"] as? String == "25%")
        #expect(volume["v"] == nil)
        let remove = try #require(list.first { $0["ca"] as? String == "remove" })
        let parent = try #require(remove["a"] as? Int)
        #expect(list[parent]["t"] as? String == "Item")
        #expect(remove["t"] as? String == "Remove")
        #expect(try find(list, "help")["h"] as? String == "/docs")
        #expect(try find(list, "r1")["ri"] as? Int == 1)
        let cell = try find(list, "cell")
        #expect(cell["ci"] as? Int == 1)
        #expect(cell["cs"] as? Int == 2)
        #expect(try find(list, "value")["t"] as? String == "Value")
    }

    @Test func inputsAndSecureSubtrees() throws {
        let runtime = Runtime(state: Model(), viewport: Vec2(480, 640)) { _, _ -> El<Model> in
            var bio: El<Model> = textInput(key: "bio", \.edit).label("Bio").size(240, 64)
            bio.editAccessWithheld = true
            return col().size(480, 640)
                .child(textInput(key: "query", \.edit).singleLine().role("searchbox").label("Find").testId("search").size(240, 32))
                .child(textInput(key: "secret", \.secret).singleLine().secure().label("Password").role("combobox")
                    .a11yValue("secret-override").size(240, 32))
                .child(col().key("private").secure().testId("private-id").size(240, 32).child(text("no-leak")))
                .child(el().key("hidden").a11yHidden().testId("hidden").size(240, 32))
                .child(bio)
        }
        _ = runtime.frame(at: 0)
        let initial = try items(runtime)
        try compareWithRust(initial, "inputs")
        #expect(initial.count == 3)
        #expect(try find(initial, "query")["v"] as? String == "intro")
        #expect(try find(initial, "query")["o"] as? String == "searchbox")
        #expect(try find(initial, "secret")["v"] == nil)
        let bio = try find(initial, "bio")
        #expect(bio["ml"] as? Bool == true && bio["ro"] as? Bool == true)

        runtime.update { _, tx in tx.focus("query") }
        _ = runtime.frame(at: 0.1)
        #expect(try items(runtime).count == 2)
        let mounted = try items(runtime, automation: true)
        #expect(try find(mounted, "query")["g"] as? String == "input")
        #expect(try find(mounted, "bio")["g"] as? String == "textarea")
        let password = try find(mounted, "secret")
        #expect(password["sec"] as? Bool == true)
        #expect(password["o"] as? String == "textbox")
        #expect(password["v"] == nil)
        for automation in [true, false] {
            let json = runtime.a11yJSON(automation: automation)
            for value in ["top-secret", "secret-override", "private-id", "no-leak", "hidden"] {
                #expect(!json.contains(value))
            }
        }
    }

    @Test func headingAndTextGeometry() throws {
        let runtime = Runtime(state: Model(), viewport: Vec2(480, 640)) { _, _ -> El<Model> in
            let line: El<Model> = row().key("row").size(200, 26).gap(3)
                .child(text("let").key("left").size(20, 26))
                .child(text("name").key("right").size(40, 26))
            return col().size(480, 640)
                .child(text("Title").key("title").role("heading").level(1).size(200, 28))
                .child(text("Ready").key("status").role("status").size(200, 28))
                .child(col().key("wrap").role("none").testId("wrapper").size(200, 28)
                    .child(text("Hello").key("name").size(120, 24)))
                .child(line)
                .child(text("straße").key("german").textCase(.uppercase).size(200, 28))
                .child(el().key("badge").role("image").label("Logo").description("Rune").size(24, 24))
        }
        _ = runtime.frame(at: 0)
        let words = try items(runtime)
        try compareWithRust(words, "words")
        let title = try find(words, "title")
        #expect(title["k"] as? String == "heading")
        #expect(title["l"] as? Int == 1)
        #expect(title["i"] as? String == "title")
        #expect(title["r"] as? [Double] == [0, 0, 200, 28])
        #expect(try find(words, "status")["lv"] as? String == "polite")
        let wrapper = try find(words, "wrap")
        #expect(wrapper["o"] == nil)
        #expect(wrapper["ti"] as? String == "wrapper")
        #expect(try find(words, "name")["a"] as? Int == 2)
        let inline = try find(words, "left")
        #expect(inline["t"] as? String == "let name")
        #expect(inline["r"] as? [Double] == [0, 84, 63, 26])
        let german = try find(words, "german")
        #expect((german["f"] as? [Any])?.last as? String == "uppercase")
        #expect(german["t"] as? String == "straße")
        #expect(try find(words, "badge")["d"] as? String == "Rune")
    }
}

extension WebAccessibilitySnapshotTests {
    @Test func presentationAndLiveOverrides() throws {
        let runtime = Runtime(state: (), viewport: Vec2(320, 400)) { _, _ -> El<Void> in
            let focus: El<Void> = col().key("focus").role("none").label("Card").focusable().size(240, 32)
                .child(el().key("open").role("button").label("Open").size(72, 24))
            let live: El<Void> = col().key("live").role("none").liveRegion(.polite).size(240, 32)
                .child(text("Saved").key("label").size(120, 24))
            return col().size(320, 400).child(focus).child(live)
                .child(text("Urgent").key("urgent").role("none").liveRegion(.assertive).size(160, 24))
                .child(text("Omitted leaf").role("presentation").size(160, 24))
                .child(col().key("inert").inert().size(200, 24).child(text("Inert child")))
                .child(col().key("none").role("none").size(200, 24)
                    .child(text("Visible").key("visible").size(180, 24)))
        }
        _ = runtime.frame(at: 0)
        let list = try items(runtime)
        #expect(list.count == 6)
        #expect(try find(list, "focus")["o"] as? String == "group")
        #expect(try find(list, "open")["a"] as? Int == 0)
        let live = try find(list, "live")
        #expect(live["lv"] as? String == "polite")
        #expect(live["o"] == nil)
        #expect(try find(list, "label")["a"] as? Int == 2)
        #expect(try find(list, "urgent")["lv"] as? String == "assertive")
        #expect(try find(list, "visible")["a"] == nil)
    }

    @Test func relationsDirectionAndSetPosition() throws {
        let runtime = Runtime(state: (), viewport: Vec2(320, 200)) { _, _ -> El<Void> in
            let tabs: El<Void> = row().key("tabs").role("tablist").dir(.rtl).size(300, 32)
                .child(el().key("toggle").role("tab").checked(true).controls("0-panel").owns("0-panel")
                    .positionInSet(2, size: 5).label("Results").size(120, 30))
            return col().size(320, 200).child(tabs)
                .child(col().key("0-panel").role("region").label("Results").size(280, 40))
                .child(el().key("invalid").role("slider").label("Slider")
                    .rangeValue(Double.nan, min: 0, max: 1).size(120, 30))
        }
        _ = runtime.frame(at: 0)
        let list = try items(runtime)
        #expect(try find(list, "tabs")["dir"] as? String == "rtl")
        #expect(try find(list, "0-panel")["i"] as? String == "0-panel")
        let toggle = try find(list, "toggle")
        #expect(toggle["dir"] == nil)
        #expect(toggle["ct"] as? String == "0-panel")
        #expect(toggle["ow"] as? String == "0-panel")
        #expect(toggle["se"] as? Bool == true)
        #expect(toggle["n"] as? [Int] == [2, 5])
        #expect(try find(list, "invalid")["rg"] == nil)
    }

    @Test func linksKeepOwnerAndIndexAfterTextReplacement() throws {
        let runtime = Runtime(state: (), viewport: Vec2(340, 150)) { _, _ -> El<Void> in
            col().size(340, 150)
                .child(text("Read Docs More Bad").key("link").size(240, 28)
                    .link(TextLink(5..<9, id: "docs", href: "/guide"))
                    .link(TextLink(10..<14, id: "action"))
                    .link(TextLink(15..<18, id: "unsafe", href: "javascript:alert(1)"))
                    .a11yReplace(0..<4, "See"))
                .child(el().key("empty").testId("frame").size(0, 0))
        }
        runtime.pageMode()
        _ = runtime.frame(at: 0)
        let list = try items(runtime)
        let item = try find(list, "link")
        let runs = try #require(item["u"] as? [Item])
        #expect(item["e"] as? Bool == true)
        #expect(runs.compactMap { $0["t"] as? String }.joined() == "See Docs More Bad")
        #expect(runs.compactMap { $0["h"] as? String } == ["/guide"])
        #expect(runs.compactMap { $0["i"] as? Int } == [0, 1])
        let path = try #require(item["p"] as? String)
        #expect(runs.compactMap { $0["p"] as? String } == [path, path])
        #expect(try find(list, "empty")["ti"] as? String == "frame")
    }
}

extension WebAccessibilitySnapshotTests {
    @Test func scrollCoordinatesStayInTheContentSpace() throws {
        let runtime = Runtime(state: (), viewport: Vec2(320, 200)) { _, _ -> El<Void> in
            col().key("panel").size(320, 120).scrollY()
                .child(el().size(120, 80).shrink(0))
                .child(text("Caption").key("target").size(160, 28).shrink(0))
                .child(el().size(80, 400).shrink(0))
        }
        _ = runtime.frame(at: 0)
        let before = try items(runtime)
        let frame = try #require(try find(before, "target")["r"] as? [Double])
        runtime.update { _, tx in tx.scrollToInstant("panel", x: 0, y: 60) }
        _ = runtime.frame(at: 0.1)
        let after = try items(runtime)
        #expect(try find(after, "panel")["sc"] as? [Double] == [0, 60])
        #expect(try find(after, "target")["r"] as? [Double] == frame)
        #expect(try find(after, "target")["a"] as? Int == 0)
    }

    @Test func pageScrollAndZoomKeepTextInCSSPixels() throws {
        let runtime = Runtime(state: (), viewport: Vec2(360, 160), pixelScale: 2) { _, cx -> El<Void> in
            cx.zoom(1.5)
            return col().size(200, 640)
                .child(row().key("outer").size(160, 32).shrink(0).scrollX()
                    .child(text("Sample").key("child").size(360, 32).shrink(0)))
                .child(el().h(590).shrink(0))
        }
        runtime.pageMode()
        _ = runtime.frame(at: 0)
        let initial = try items(runtime)
        let scroll = try find(initial, "outer")
        #expect(scroll["k"] as? String == "scroll_x")
        let path = try #require(scroll["p"] as? String)
        let child = try find(initial, "child")
        let first = try #require(child["r"] as? [Double])
        #expect(first[2] == 540)
        #expect(child["a"] as? Int == 0)
        #expect(runtime.setPageScrollX(path, x: 75))
        _ = runtime.frame(at: 0.1)
        #expect(try find(items(runtime), "child")["r"] as? [Double] == first)
    }
}
