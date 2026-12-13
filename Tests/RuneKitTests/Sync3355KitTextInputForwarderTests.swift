import Foundation
import Testing
@testable import RuneKit
@testable import Rune

/// The kit fields forward the 19d4ccfee / 226090a5e / 17b7cc5ac inner-text builders
/// (`text_input/mod.rs` `rich_forwarders!`) to their inner `textInput`.
@Suite("Sync3355 Kit text field rich forwarders")
struct Sync3355KitTextInputForwarderTests {
    struct S { var edit = TextEdit("let a = 1\nlet b = 2") }

    /// The inner editable text element (the one carrying the edit lens).
    private static func inner(_ e: El<S>) -> El<S>? {
        if e.hasEditLens { return e }
        for c in e.children {
            if let hit = inner(c) { return hit }
        }
        return nil
    }

    @Test func nativeAndPortableNamesFocusTheSameMountedEditor() throws {
        let kit = Kit.neutral(dark: false)
        let fields = [
            TextInput<S>(key: "name", \.edit).label("Name").build(kit),
            TextArea<S>(key: "name", \.edit).label("Notes").build(kit),
            TextField<S>(key: "name", "Title", \.edit).build(kit),
        ]
        for (i, field) in fields.enumerated() {
            let rt = Runtime(state: S(edit: TextEdit()), viewport: Vec2(350, 240), pixelScale: 1) { _, _ in field }
            _ = rt.frame(at: 0)
            let tree = try #require(JSONSerialization.jsonObject(with: rt.headlessTreeJSONData()) as? [String: Any])
            let elements = try #require(tree["elements"] as? [[String: Any]])
            let input = try #require(elements.first { $0["key"] as? String == "input" })
            let path = try #require(input["path"] as? String)
            if i == 2 { #expect(path == "name/wrapper/input") }
            for (step, key) in ["input", path, "name-input"].enumerated() {
                let t = Double(step) + 0.1
                rt.update { _, tx in tx.focus(key) }
                _ = rt.frame(at: t)
                #expect(rt.element(byKey: "name-input")?.focused == true)
                _ = rt.keyDown(KeyEvent(key: .text("a")), at: t + 0.01)
                _ = rt.frame(at: t + 0.02)
                #expect(rt.state.edit.text == String(repeating: "a", count: step + 1))
                rt.update { _, tx in tx.blur() }
                _ = rt.frame(at: t + 0.03)
                #expect(rt.element(byKey: "name-input")?.focused == false)
            }
        }
    }

    @Test func noWrapRangesAccumulateOnBoundText() throws {
        let kit = Kit.neutral(dark: false)
        let fields = [
            TextInput<S>(key: "ti", \.edit).noWrapRange(0..<3).noWrapRange(10..<13).build(kit),
            TextArea<S>(key: "ta", \.edit).noWrapRanges([0..<3, 10..<13]).build(kit),
            TextField<S>(key: "tf", "Code", \.edit).noWrapRange(0..<3).noWrapRanges([10..<13]).build(kit),
        ]
        for node in fields {
            let field = try #require(Self.inner(node))
            #expect(field.textStyle.noWrapRanges == [0..<3, 10..<13])
        }
    }

    @Test("TextInput, TextArea and TextField forward code-block, conceal, replacements and byte order")
    func forwardsToInnerText() throws {
        let k = Kit.neutral(dark: true)
        let expectedCode = CodeBlockStyle.default.lineNumbers(true)
        let built: [El<S>] = [
            TextInput<S>(key: "ti", \.edit)
                .codeLineNumbers(true).conceal([0..<4]).replaceRange(4..<5, "→").textByteOrder(true).build(k),
            TextArea<S>(key: "ta", \.edit)
                .codeLineNumbers(true).conceal([0..<4]).replaceRange(4..<5, "→").textByteOrder(true).build(k),
            TextField<S>(key: "tf", "Code", \.edit)
                .codeLineNumbers(true).conceal([0..<4]).replaceRange(4..<5, "→").textByteOrder(true).build(k),
        ]
        for el in built {
            let field = try #require(Self.inner(el))
            #expect(field.textStyle.codeBlockStyle == expectedCode)
            #expect(field.textStyle == field.textStyle.byteOrder(true))
            let concealed = field.runtimeExtras[EditDisplayTransformKey.concealed] as? [Range<Int>]
            #expect(concealed == [0..<4])
            #expect(field.replacementsOverride != nil)
        }
    }
}

extension Sync3355KitTextInputForwarderTests {
    @Test func substitutionOverridesApplyToTheInnerFieldInCallOrder() throws {
        let kit = Kit.neutral(dark: false)
        let fields = [
            TextInput<S>(key: "input", \.edit)
                .textSubstitutions(.none).smartQuotes().smartDashes(false).textReplacement().build(kit),
            TextArea<S>(key: "area", \.edit)
                .textSubstitutions(.prose).smartDashes(false).textReplacement().smartQuotes().build(kit),
            TextField<S>(key: "field", "Name", \.edit)
                .smartDashes().textSubstitutions(.none).smartQuotes().textReplacement().build(kit),
        ]
        for node in fields {
            let field = try #require(Self.inner(node))
            let source = try #require(field.handlers.fieldSubstitutionSource)
            let resolved = source.settings.resolve(.prose)
            #expect(resolved.smartQuotes && !resolved.smartDashes && resolved.textReplacement)
        }
    }
}
