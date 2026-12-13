import Foundation
import Testing
@testable import Rune

/// Web DOM-mirror side of upstream 320e59160 (test ids), 42b15002b (unknown virtual set size),
/// 4713dca96 (`positionedText` runs) and efdfd97e1 (automation mode).
@Suite
struct Sync3355MobileWebA11yTests {
    private func object(_ bytes: Data?) throws -> [String: Any] {
        let data = try #require(bytes)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// Flattens a full snapshot (`root`) or a patch (`nodes`) into nodes keyed by path.
    private func nodes(_ packet: [String: Any]) -> [[String: Any]] {
        var out: [[String: Any]] = []
        func visit(_ node: [String: Any]) {
            out.append(node)
            for child in node["children"] as? [[String: Any]] ?? [] { visit(child) }
        }
        if let root = packet["root"] as? [String: Any] { visit(root) }
        out.append(contentsOf: packet["nodes"] as? [[String: Any]] ?? [])
        return out
    }

    private func node(_ packet: [String: Any], suffix: String) -> [String: Any]? {
        nodes(packet).first { ($0["path"] as? String)?.hasSuffix(suffix) == true }
    }

    // MARK: - 320e59160 `App::test_id_attribute` normalization

    @Test func testIdAttributeValidatesNormalizesAndRejectsUnsafeNames() {
        #expect(WebTestIdAttribute.defaultName == "data-testid")
        let valid: [(String, String)] = [
            ("data-testid", "data-testid"), ("data-qa", "data-qa"), ("data-test-id", "data-test-id"),
            ("data_e2e_1", "data_e2e_1"), ("data-TestId", "data-testid"), ("QA-ID", "qa-id"),
            ("test-id", "test-id"), ("one-testid", "one-testid"),
        ]
        for (input, want) in valid {
            #expect(WebTestIdAttribute.normalize(input) == want, "expected valid attribute for \(input)")
        }
        let invalid = [
            "", " ", " data-qa", "data-qa ", "data qa", "123-id", "-data-qa", "_data_qa", "data.qa", "data:qa",
            "data-qa=1", "data-qa\"x", "data<qa>", "onclick", "ONLOAD", "onmouseover", "aria-label", "ARIA-HIDDEN",
            "data-rune-a11y", "data-rune-static", "id", "ID", "class", "style", "role", "href", "src", "tabindex",
            "type", "name", "value", "dir", "lang", "dätä-qa",
        ]
        for input in invalid {
            #expect(WebTestIdAttribute.normalize(input) == nil, "expected \(input) to be rejected")
        }
        #expect(WebTestIdAttribute.resolve(nil) == "data-testid")
        #expect(WebTestIdAttribute.resolve("data-QA") == "data-qa")
        #expect(WebTestIdAttribute.resolve("onclick") == "data-testid")
        #expect(WebTestIdAttribute.resolve("bad attr!") == "data-testid")
    }

    // MARK: - efdfd97e1 `App::web_automation`

    @Test func appWebAutomationBuilderDefaultsOffAndSetsFlag() {
        let app = App<Int>(title: "Auto", size: Vec2(40, 40), state: 0) { _, _ in el() }
        #expect(!app.isWebAutomation)
        #expect(app.webAutomation(true).isWebAutomation)
        #expect(!app.webAutomation(true).webAutomation(false).isWebAutomation)
    }

    // MARK: - Keyed patcher parity (`patch.rs` item JSON)

    @Test func mirrorItemSerializesTestIdSecureRunRectsAndUnknownSetSize() throws {
        var patcher = WebA11yPatchState()
        var row = WebA11yMirrorItem(kind: "group", path: "0/row", rect: [0, 0, 200, 28])
        row.tag = "div"
        row.testId = "list-row"
        var option = WebA11yMirrorItem(kind: "button", path: "0/row/opt", rect: [4, 4, 80, 20])
        option.role = "option"
        option.parent = 0
        option.setPosition = (3, nil)
        var tab = WebA11yMirrorItem(kind: "button", path: "0/tab", rect: [0, 40, 80, 20])
        tab.role = "tab"
        tab.setPosition = (1, 2)
        var password = WebA11yMirrorItem(kind: "textbox", path: "0/pw", rect: [0, 70, 120, 24])
        password.tag = "input"
        password.secure = true
        password.testId = "password-input"
        var pdf = WebA11yMirrorItem(kind: "text", path: "0/pdf", rect: [0, 100, 300, 200])
        pdf.runs = [WebA11yRun(text: "Header line\n", rect: [10, 20, 88, 14]),
                    WebA11yRun(text: "docs", href: "https://example.com/docs", path: "0/pdf", link: 0, rect: [58, 50, 32, 14])]
        let first = patcher.diff(items: [row, option, tab, password, pdf])
        let patch = try #require(first)
        let upserts = try #require(patch["u"] as? [[String: Any]])
        let byPath = Dictionary(uniqueKeysWithValues: upserts.map { ($0["p"] as! String, $0) })
        #expect(byPath["0/row"]?["ti"] as? String == "list-row")
        #expect(byPath["0/row"]?["o"] == nil)
        #expect(byPath["0/row/opt"]?["n"] as? [Int] == [3, -1])
        #expect(byPath["0/tab"]?["n"] as? [Int] == [1, 2])
        #expect(byPath["0/pw"]?["sec"] as? Bool == true)
        #expect(byPath["0/pw"]?["ti"] as? String == "password-input")
        #expect(byPath["0/pw"]?["v"] == nil)
        let runs = try #require(byPath["0/pdf"]?["u"] as? [[String: Any]])
        #expect(runs[0]["r"] as? [Float] == [10, 20, 88, 14])
        #expect(runs[1]["h"] as? String == "https://example.com/docs")
        #expect(runs[1]["r"] as? [Float] == [58, 50, 32, 14])
        // Automation textboxes render as their form control tag; plain mirrors stay <div>.
        #expect(password.htmlTag == "input")
        #expect(WebA11yMirrorItem(kind: "textbox", path: "x", rect: [0, 0, 1, 1]).htmlTag == "div")
        #expect(!WebA11yRun(text: "x", rect: [0, 0, 1, 1]).isPlain)

        // Changing only the test id upserts the item; clearing the wrapper removes it.
        row.testId = "renamed"
        let second = patcher.diff(items: [row, option, tab, password, pdf])
        let changed = try #require(second)
        let changedUpserts = try #require(changed["u"] as? [[String: Any]])
        #expect(changedUpserts.count == 1 && changedUpserts[0]["ti"] as? String == "renamed")
        option.parent = nil
        let third = patcher.diff(items: [option, tab, password, pdf])
        let removed = try #require(third)
        #expect((removed["d"] as? [String])?.contains("div:0/row") == true)
    }

    // MARK: - 4713dca96 positioned text runs

    private static func page(_ lines: [(String, Float, Float, Float, Float)], trailingNewline: Bool = false) -> PositionedText {
        var text = ""
        var rects: [[Float]] = []
        for (idx, line) in lines.enumerated() {
            var x = line.1
            for c in line.0.unicodeScalars {
                text.unicodeScalars.append(c)
                rects.append([x, line.2, line.3, line.4])
                x += line.3
            }
            if idx + 1 < lines.count || trailingNewline {
                text.append("\n")
                rects.append([0, 0, 0, 0])
            }
        }
        return PositionedText.new(text, rects: rects).viewBox(600, 400)
    }

    @Test func positionedRunsMirrorPerLineAndInlineLinkRunsInReadingOrder() throws {
        let page = Self.page([("Header line", 10, 20, 8, 14), ("Visit docs now", 10, 50, 8, 14)])
        let link = TextLink(18..<22, id: "https://example.com/docs", help: "Open docs")
        let runs = WebA11yPositionedRuns.runs(path: "0/pdf", text: page, links: [link], scale: [1, 1])
        #expect(runs.count == 4, "line 0 + prefix + link + suffix")
        #expect(runs[0].text == "Header line\n")
        #expect(runs[0].rect == [10, 20, 88, 14])
        #expect(runs[1].text == "Visit ")
        #expect(runs[1].rect == [10, 50, 48, 14])
        #expect(runs[2].text == "docs")
        #expect(runs[2].href == "https://example.com/docs")
        #expect(runs[2].description == "Open docs")
        #expect(runs[2].link == 0 && runs[2].path == "0/pdf")
        #expect(runs[2].rect == [58, 50, 32, 14])
        #expect(runs[3].text == " now")
        #expect(runs[3].rect == [90, 50, 32, 14])
        #expect(runs.map(\.text).joined() == page.text, "concatenated runs preserve exact reading-order text")

        let half = WebA11yPositionedRuns.runs(path: "0/pdf", text: page, links: [], scale: [0.5, 0.5])
        #expect(half.count == 2)
        #expect(half[0].rect == [5, 10, 44, 7])
        #expect(WebA11yPositionedRuns.runs(path: "e", text: PositionedText.new("", rects: []), links: [], scale: [1, 1]).isEmpty)
    }

    @Test func oversizedPositionedTextFallsBackToPlainRuns() {
        let line = String(repeating: "x", count: 40)
        let lines = (0..<(WebA11yPositionedRuns.maxMirrorLines + 1)).map { (line, Float(0), Float($0 * 10), Float(1), Float(10)) }
        let page = Self.page(lines)
        let runs = WebA11yPositionedRuns.runs(path: "big", text: page, links: [], scale: [1, 1])
        #expect(runs.count == 1)
        #expect(runs[0].rect == nil)
        #expect(runs[0].text == page.text)
    }

    @MainActor @Test func positionedTextWebMirrorCarriesRunsAndDispatchesLinks() throws {
        struct Model { var presses = 0 }
        let page = Self.page([("Header line", 10, 20, 8, 14), ("Visit docs now", 10, 50, 8, 14)])
        let link = TextLink(18..<22, id: "https://example.com/docs", help: "Open docs")
        let runtime = Runtime<Model>(state: Model(), viewport: Vec2(600, 400)) { _, _ in
            col().size(600, 400).child(
                positionedText(page).key("pdf").size(600, 400).link(link).onLink { state, _, _ in state.presses += 1 }
            )
        }
        _ = runtime.frame(at: 0)
        let mirror = WebAccessibilityProjection()
        mirror.enablePatches()
        let packet = try object(mirror.update(runtime))
        let pdf = try #require(node(packet, suffix: "pdf"))
        let runs = try #require(pdf["runs"] as? [[String: Any]])
        #expect(runs.count == 4)
        #expect(runs[0]["text"] as? String == "Header line\n")
        #expect(runs[0]["rect"] as? [Double] == [10, 20, 88, 14])
        #expect(runs[2]["href"] as? String == "https://example.com/docs")
        #expect(runs[2]["rect"] as? [Double] == [58, 50, 32, 14])
        #expect(mirror.update(runtime) == nil, "idle frame emits no patch")

        let path = try #require(pdf["path"] as? String)
        let handled = WebAccessibilityProjection.performLinkAction(path + "#link-0", action: .press, in: runtime, at: 0.1)
        #expect(handled == true)
        #expect(runtime.state.presses == 1)
        let unknown = WebAccessibilityProjection.performLinkAction(path + "#link-4", action: .press, in: runtime, at: 0.1)
        #expect(unknown == false)
    }

    @Test func positionedTextMirrorScalesWithLiveScaleAndNeverLeaksSecureText() throws {
        let page = Self.page([("Scaled", 10, 20, 10, 12)])
        let secret = Self.page([("SECRET-PDF", 10, 20, 10, 12)])
        let empty = PositionedText.new("", rects: [])
        let zoom = Live<Float>(1.0)
        let runtime = Runtime<Int>(state: 0, viewport: Vec2(600, 400)) { _, _ in
            col().size(600, 400).children([
                row().children([
                    text("Prefix").key("pre"),
                    el().size(300, 200).origin(0, 0).liveScale(zoom.binding).child(positionedText(page).key("pdf").wFull().hFull()),
                ]),
                positionedText(secret).key("sec").size(200, 40).secure(),
                positionedText(empty).key("emp").size(200, 40),
            ])
        }
        _ = runtime.frame(at: 0)
        let mirror = WebAccessibilityProjection()
        mirror.enablePatches()
        let full = try #require(mirror.update(runtime))
        #expect(!String(decoding: full, as: UTF8.self).contains("SECRET-PDF"), "secure positioned text never enters the mirror")
        #expect(mirror.update(runtime) == nil)
        let packet = try object(full)
        #expect(node(packet, suffix: "emp")?["runs"] == nil, "empty positioned text has no runs")
        let pdf = try #require(node(packet, suffix: "pdf"))
        // 300x200 element with a 600x400 view box => 0.5x.
        #expect((pdf["runs"] as? [[String: Any]])?.first?["rect"] as? [Double] == [5, 10, 30, 6])

        let commits = runtime.commitCount
        zoom.set(2.0)
        _ = runtime.frame(at: 0.1)
        #expect(runtime.commitCount == commits)
        let patch = try object(mirror.update(runtime))
        let updated = try #require(node(patch, suffix: "pdf"), "live scale re-sends the positioned item")
        #expect((updated["runs"] as? [[String: Any]])?.first?["rect"] as? [Double] == [10, 20, 60, 12])
    }
}

extension Sync3355MobileWebA11yTests {
    @Test func plainAndPositionedLinksShareValidationAndNeverRetargetInvalidHrefs() throws {
        let text = "a b c d e f g h i"
        let page = Self.page([(text, 0, 0, 8, 14)])
        let targets = ["/chat", "?q", "#here", "./local", "../up", "opaque", "https://ok.test", "javascript:bad", "plain"]
        var links = targets.enumerated().map { index, id in TextLink(index * 2..<(index * 2 + 1), id: id) }
        links[0].help = " a  "
        links[6].href = "javascript:bad"
        links[8].href = "notes/42"
        links[8].help = "  Read notes  "
        for runs in [WebA11yPositionedRuns.plainRuns(path: "page", text: text, links: links),
                     WebA11yPositionedRuns.runs(path: "page", text: page, links: links, scale: [1, 1])] {
            #expect(runs.map(\.text).joined() == text)
            #expect(runs.compactMap(\.link) == [0, 1, 2, 3, 4, 5, 8])
            #expect(runs.compactMap(\.href) == ["/chat", "?q", "#here", "./local", "../up", "notes/42"])
            #expect(runs.compactMap(\.description) == ["Read notes"])
        }
    }
}

extension Sync3355MobileWebA11yTests {
    @MainActor @Test func hostAutomationControlsTheRuntimeSnapshot() throws {
        struct Model { var query = TextEdit("initial") }
        let spec = AppSpec<Model>(title: "Automation", size: Vec2(200, 100), state: Model()) { _, _ in
            textInput(key: "search", \.query).singleLine().testId("query").size(140, 28)
        }
        var config = WebAppConfig()
        config.webAutomation = true
        config.testIdAttribute = "data-query"
        let host = WebAppHost(spec: spec, config: config)
        _ = host.renderScene(at: 0)
        host.runtime.update { _, tx in tx.focus("search") }
        _ = host.renderScene(at: 0.1)
        #expect(host.runtime.testIdAttribute == "data-query")
        #expect(host.runtime.a11yJSON(automation: false) == "[]")
        let json = host.runtime.a11yJSON()
        #expect(json.contains(#""g":"input""#))
        #expect(json.contains(#""ti":"query""#))
        #expect(json.contains(#""v":"initial""#))
    }
}
