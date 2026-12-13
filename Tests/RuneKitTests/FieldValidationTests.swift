import Foundation
import Testing
@testable import Rune
import RuneKit

@Suite("Field validation and accessible control descriptions")
struct FieldValidationTests {
    private struct Model {
        var password = TextEdit()
        var error: String?
    }

    private func find<State>(_ key: String, in field: El<State>) -> El<State>? {
        if field.keyId == key { return field }
        for child in field.children {
            if let found = find(key, in: child) { return found }
        }
        return nil
    }

    @Test(arguments: [false, true])
    func errorReplacesTheSuffixAndPreservesPrefixStyle(_ dark: Bool) throws {
        let kit = Kit.neutral(dark: dark)
        let field = Field<Model>().label("User name").prefix("Shown on your profile").suffix("Use lowercase")
        for message in [nil, "", " ", "\n\t"] {
            let valid = field.error("Required").errorOpt(message).build(kit)
            let suffix = try #require(find("suffix", in: valid))
            #expect(suffix.textColor == kit.c.textMuted)
            #expect(suffix.textStyle.weight == kit.ty.small.weight)
            #expect(suffix.isA11yHidden)
            #expect(find("error", in: valid) == nil)
            #expect(valid.a11yDescription == "Shown on your profile. Use lowercase")
        }
        let invalid = field.errorOpt("Already in use").build(kit)
        #expect(find("suffix", in: invalid) == nil)
        #expect(find("prefix", in: invalid)?.textColor == kit.c.textMuted)
        let error = try #require(find("error", in: invalid))
        #expect(error.textColor == kit.c.danger.fg)
        #expect(error.textStyle.weight == kit.ty.smallMedium.weight)
        #expect(error.a11yLive == .assertive && !error.isA11yHidden)
        #expect(invalid.a11yDescription == "Shown on your profile. Already in use")
    }

    @Test func liveRegionAndDescriptionFollowValidationState() throws {
        let kit = Kit.neutral(dark: true)
        let rt = Runtime(state: Model(), viewport: Vec2(400, 240)) { state, _ in
            let control = TextInput(key: "password", \Model.password).label("Password")
                .width(nil).secure().invalid(state.error != nil).build(kit).key("wrapper")
            return Field<Model>().label("Password").prefix("At least 12 characters")
                .control(control).suffix("Stored in your system keychain.")
                .errorOpt(state.error).build(kit).key("field")
        }
        for (index, message) in [nil, "Password is required", nil].enumerated() {
            if index > 0 { rt.update { state, _ in state.error = message } }
            _ = rt.frame(at: Double(index) / 60)
            let tree = try JSONSerialization.jsonObject(with: Data(rt.accessibilityJSON().utf8))
            var nodes: [String: [String: Any]] = [:]
            func visit(_ node: Any) {
                guard let values = node as? [String: Any] else { return }
                if let key = values["key"] as? String { nodes[key] = values }
                (values["children"] as? [Any])?.forEach(visit)
            }
            visit(tree)
            let group = try #require(nodes["field"])
            let control = try #require(nodes["password-input"])
            let states = control["states"] as? [String] ?? []
            #expect(states.contains("invalid") == (message != nil))
            #expect(control["description"] as? String == message)
            #expect(nodes["wrapper"]?["description"] == nil)
            if let message {
                #expect(group["description"] as? String == "At least 12 characters")
                let live = try #require(nodes["error"])
                #expect(live["role"] as? String == "label")
                #expect(live["name"] as? String == message)
                #expect((live["states"] as? [String])?.contains("live-assertive") == true)
            } else {
                #expect(group["description"] as? String == "At least 12 characters. Stored in your system keychain.")
                #expect(nodes["error"] == nil)
            }
        }
    }

    @Test func descriptionsMergeOnTheControlAndLeaveNeighborActionsAlone() throws {
        let kit = Kit.neutral(dark: false)
        func validate(_ control: El<Model>, _ error: String, key: String) throws -> El<Model> {
            let field = Field<Model>().control(control).error(error).build(kit)
            return try #require(find(key, in: field))
        }
        let slug = TextInput(key: "path", \Model.password).description("Must be relative.").build(kit)
        let badPath = try validate(slug, "Starts with /", key: "path-input")
        #expect(badPath.a11yDescription == "Must be relative. Starts with /")
        #expect(!badPath.a11yInvalid)
        let disabled = TextInput(key: "user", \Model.password).description("Required").disabled().build(kit)
        let locked = try validate(disabled, "Required", key: "user-input")
        #expect(locked.a11yDisabled && !locked.a11yInvalid)
        #expect(locked.a11yDescription == "Required")
        let area = TextArea(key: "notes", \Model.password).description("Markdown supported")
            .trailing(el().key("send").role(.button).label("Send")).build(kit)
        let notes = try validate(area, "Too long", key: "notes-input")
        #expect(notes.a11yDescription == "Markdown supported. Too long")
        #expect(try validate(area, "Too long", key: "send").a11yDescription == nil)
        let checkbox: El<Model> = el().role(.checkbox).description("Updated today!").key("accept")
        #expect(try validate(checkbox, "Must accept", key: "accept").a11yDescription == "Updated today! Must accept")
        let raw = textInput(key: "raw", \Model.password)
        #expect(try validate(raw, "Raw error", key: "raw").a11yDescription == "Raw error")
    }

    @Test func longValidationMessagesIncreaseFieldHeight() throws {
        let kit = Kit.neutral(dark: true)
        let rt = Runtime(state: Model(), viewport: Vec2(600, 400)) { _, _ in
            func host(_ tag: String, _ message: String) -> El<Model> {
                let input = TextInput(key: tag, \Model.password)
                    .label("Host").width(nil).invalid().build(kit).key("control-\(tag)")
                let field = Field<Model>().label("Host").control(input)
                    .suffix("Hidden help text").error(message).build(kit).key("field-\(tag)")
                return col().key("box-\(tag)").w(240).child(field)
            }
            return row().gap(16)
                .child(host("short", "Required"))
                .child(host("long", "Please enter a valid hostname, without a protocol or a path. For example, enter host.example.org and leave the HTTPS prefix out."))
        }
        _ = rt.frame(at: 0)
        let elements = rt.elements()
        let messages = elements.filter { $0.key == "error" }.map(\.rect).sorted { $0[0] < $1[0] }
        try #require(messages.count == 2)
        let short = try #require(elements.first { $0.key == "field-short" }).rect
        let long = try #require(elements.first { $0.key == "field-long" }).rect
        let control = try #require(elements.first { $0.key == "control-long" }).rect
        #expect(abs(messages[0][3] - 11) < 0.5)
        #expect(messages[1][2] <= 240.5)
        #expect(messages[1][3] >= messages[0][3] * 2 - 0.5)
        #expect(control[1] + control[3] <= messages[1][1] + 0.5)
        #expect(messages[1][1] + messages[1][3] <= long[1] + long[3] + 0.5)
        #expect(long[3] > short[3] + messages[0][3] - 0.5)
    }
}
