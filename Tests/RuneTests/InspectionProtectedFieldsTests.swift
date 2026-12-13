#if !os(WASI)
import Foundation
import Testing
@testable import Rune

@Suite("Protected field inspection and semantic capture")
struct InspectionProtectedFieldsTests {
    private struct Model {
        var edit = TextEdit("SECRET_INPUT")
    }

    private func sample() -> Runtime<Model> {
        let rt = Runtime(state: Model(), viewport: Vec2(380, 300), pixelScale: 1) { _, _ in
            let direct: El<Model> = text("SECRET_VALUE").key("direct").size(300, 24)
                .secure().label("SECRET_LABEL").help("SECRET_HELP")
                .description("SECRET_DESCRIPTION").a11yValue("SECRET_AUTH_VALUE")
            let field = textInput(key: "editor", \Model.edit).singleLine().size(300, 28)
                .label("SECRET_FIELD").help("SECRET_FIELD_HINT")
            let child: El<Model> = text("SECRET_CHILD").key("child").size(300, 24)
                .label("SECRET_CHILD_LABEL").help("SECRET_TOOLTIP").description("SECRET_CHILD_DESC")
            let link: El<Model> = text("SECRET_LINK").key("linked")
                .link(TextLink(0..<11, id: "link", label: "SECRET_LINK_LABEL"))
            let host: El<Model> = col().key("host").secure().label("SECRET_PANEL").w(320)
                .child(child)
                .child(col().key("nested").child(link))
                .child(field)
            let reference: El<Model> = el().key("reference").role(.button).size(300, 24)
                .labelledBy("child").describedBy("linked")
            let visible: El<Model> = text("PUBLIC_TEXT").key("public").size(300, 24)
                .label("PUBLIC_LABEL").help("PUBLIC_HELP").description("PUBLIC_DESC")
            return col().size(380, 300).child(direct).child(host).child(reference).child(visible)
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @MainActor
    @Test(arguments: [false, true])
    func nestedAndSyntheticIdentitiesCannotRevealProtectedContent(native: Bool) throws {
        let rt = sample()
        if native { _ = rt.renderFrame(at: 0.1) }
        let names = ["direct", "host", "child", "nested", "linked", "editor"]
        let elements = rt.elements()
        #expect(!elements.contains { $0.path.contains("#link-") })
        #expect(!String(describing: elements).contains("SECRET_"))
        for name in names {
            let item = try #require(elements.first { $0.key == name })
            #expect(rt.elementIsSecure(item.path))
            #expect(item.secure && item.label == nil && item.a11yDescription == nil)
            #expect(item.a11yInput?.description == nil)
            #expect(item.help == nil && item.text == nil && item.a11yValue == nil)
            #expect(item.selected == nil && item.editRange == nil && item.textSize == nil)
            #expect(item.preeditRange == nil && !item.textCut)
            let query = InspectionQuery(key: name).evaluate(rt, window: "main", frame: 1)
            let found = try #require(query["match"] as? InspectionObject)
            #expect(found["secure"] as? Bool == true)
            #expect(!String(describing: found).contains("SECRET_"))
        }
        let link = try #require(elements.first { $0.key == "linked" })
        #expect(rt.elementIsSecure(link.path + "#link-0"))
        for query in [InspectionQuery(text: "SECRET_"), InspectionQuery(label: "SECRET_")] {
            #expect(query.evaluate(rt, window: "main", frame: 1)["total"] as? Int == 0)
        }
        #expect(!InspectionWait(text: "SECRET_").matches(rt, frame: 1, idle: true))
        #expect(InspectionWait(text: "PUBLIC_TEXT").matches(rt, frame: 1, idle: true))
        let tracker = InspectionSemantics()
        let snap = tracker.observe(rt, policy: .allowlist(keys: names + ["public"]))
        #expect(!snap.nodes.contains { node in names.contains { node.staticName == $0 } })
        #expect(snap.nodes.contains { $0.staticName == "public" })
    }

    @Test func ancestorFiltersEndAtAnExactPathSegment() {
        let rt = Runtime(state: (), viewport: Vec2(300, 80), pixelScale: 1) { _, _ in
            col().key("root")
                .child(col().key("area").child(text("Value A").key("inside")))
                .child(col().key("area2").child(text("Value B").key("outside")))
        }
        _ = rt.frame(at: 0)
        let result = InspectionQuery(text: "Value", within: "area").evaluate(rt, window: "main", frame: 1)
        #expect(result["total"] as? Int == 1)
        #expect((result["match"] as? InspectionObject)?["key"] as? String == "inside")
    }

    @Test func secureTooltipAndRelatedNamesStayOutOfInspection() throws {
        let rt = sample()
        let box = try #require(rt.elements().first { $0.key == "child" }?.rect)
        rt.pointerMove(to: Vec2(box[0] + 8, box[1] + 8), at: 0.1)
        _ = rt.frame(at: 0.1)
        let now = 0.12 + rt.helpDelay
        _ = rt.frame(at: now)
        #expect(rt.helpTooltip()?.text == "SECRET_TOOLTIP")
        #expect(rt.helpTooltipIsSecure())
        let tree = InspectionSemantics().tree(rt, window: "main", frame: 3, idle: true, time: now)
        let body = try #require(tree["tree"] as? InspectionObject)
        #expect(body["tooltip"] == nil)
        #expect(body["pointer"] != nil)
        let rows = try #require(body["elements"] as? [InspectionObject])
        #expect(!rows.contains { ($0["path"] as? String)?.contains("#link-") == true })
        let visible = try #require(rows.first { $0["key"] as? String == "public" })
        #expect(visible["layerOpacity"] != nil && visible["textStyle"] != nil)
        for row in rows where row["secure"] as? Bool == true {
            for field in ["text", "value", "a11yValue", "label", "help", "description", "selected",
                          "textSize", "textCut", "baseline", "caret", "selection"] {
                #expect(row[field] == nil)
            }
        }
        let data = try JSONSerialization.data(withJSONObject: tree)
        let result = String(decoding: data, as: UTF8.self)
        #expect(!result.contains("SECRET_"))
        for value in ["PUBLIC_TEXT", "PUBLIC_LABEL", "PUBLIC_HELP", "PUBLIC_DESC"] {
            #expect(result.contains(value))
        }
        // Native clients may announce the authored name of a protected field.
        // A public reference to a hidden descendant must never reveal its name.
        let native = rt.accessibilityJSON()
        #expect(native.contains("SECRET_LABEL"))
        #expect(!native.contains("SECRET_CHILD_LABEL"))
        #expect(!native.contains("SECRET_LINK_LABEL"))
    }
}
#endif
