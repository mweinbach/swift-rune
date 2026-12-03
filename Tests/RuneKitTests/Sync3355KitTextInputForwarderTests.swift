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
