import Testing
@testable import Rune

@Suite("Secret editor")
struct SecretInputParityTests {
    @Test("Masking, redaction and revisions follow content and visibility")
    func visibility() {
        let field = SecretInput("päss🔐")
        #expect(field.isSingleLine && field.revision == 0)
        #expect(field.withDisplay { $0 } == "•••••")
        #expect(field.toggleVisibility() == .revealed && field.revision == 1)
        #expect(field.withDisplay { $0 } == "päss🔐")
        #expect(String(reflecting: field) == "Secret(***)")
        #expect(Mirror(reflecting: field).children.isEmpty)
        field.setVisibility(.revealed)
        #expect(field.revision == 1)
        field.setFocused(true)
        field.setSelection(anchor: 0, focus: field.len)
        #expect(field.revision == 1 && field.hasSelection)
        field.setRevealed(false)
        field.setSingleLine(false)
        #expect(field.revision == 2 && field.masking == .hidden(multiline: true))
        #expect(field.withDisplay { $0 } == TextEdit.multilineSecureMask)
    }

    @Test("Hidden and revealed editors both reject clipboard extraction, undo and IME")
    func secureEditing() {
        for visibility in [SecretVisibility.hidden, .revealed] {
            let field = SecretInput("alpha").withVisibility(visibility)
            field.setSelection(anchor: 0, focus: field.len)
            let before = field.revision
            for key in ["c", "x"] {
                let result = field.key(KeyEvent(key: .text(key), mods: Mods(ctrl: true)), platform: .linux)
                #expect(result == .ignored)
            }
            #expect(field.revision == before)
            field.setCaret(field.len)
            field.insert("\r\nbeta\ngamma")
            field.paste("1\n2\r3")
            #expect(field.ctEqSecret(SecretString("alphabetagamma123")))
            #expect(field.revision > before)
            let after = field.revision
            field.key(KeyEvent(key: .command("z"), mods: Mods(ctrl: true)), platform: .linux)
            field.ime(.commit("仮名"))
            #expect(field.ctEqSecret(SecretString("alphabetagamma123")))
            #expect(field.revision == after)
        }
    }

    @Test("Submit transfers ownership, conceal discards bytes, and clear releases capacity")
    func transfer() {
        let field = SecretInput("submit-me").withVisibility(.revealed)
        let address = field.withUTF8 { UInt(bitPattern: $0.baseAddress) }
        let secret = field.takeSecret()
        #expect(field.isEmpty && !field.isRevealed)
        #expect(secret.ctEqStr("submit-me"))
        #expect(secret.withUTF8 { UInt(bitPattern: $0.baseAddress) } == address)
        field.replace(secret)
        #expect(secret.isEmpty)
        field.conceal()
        #expect(!field.isRevealed && field.exposeSecret { $0 } == "•••••••••")
        field.clearAndHide()
        #expect(field.capacity == 0 && field.isEmpty)
        field.setInputBudget(.utf16User(4))
        field.paste("ab🚀xyz")
        #expect(field.ctEqSecret(SecretString("ab🚀")))
        field.insert("q")
        #expect(field.ctEqSecret(SecretString("ab🚀q")))
    }

    @MainActor
    @Test("Secure input bindings update on edits and leave idle frames unchanged")
    func runtimeBinding() throws {
        struct Form { let password = SecretInput() }
        let runtime = Runtime(state: Form(), viewport: Vec2(240, 80)) { _, _ in
            secretInput(key: "pw", \Form.password).size(200, 32)
        }
        _ = runtime.frame(at: 0)
        runtime.pointerDown(at: Vec2(20, 16), at: 0.01)
        runtime.pointerUp(at: Vec2(20, 16), at: 0.02)
        _ = runtime.frame(at: 0.03)
        #expect(runtime.state.password.revision == 0)
        _ = runtime.keyDown(KeyEvent(key: .text("a")), at: 0.04)
        let first = runtime.state.password.revision
        #expect(first > 0 && runtime.state.password.ctEqSecret(SecretString("a")))
        _ = runtime.frame(at: 0.05)
        #expect(runtime.state.password.revision == first)
        _ = runtime.keyDown(KeyEvent(key: .text("b")), at: 0.06)
        _ = runtime.frame(at: 0.07)
        #expect(runtime.state.password.revision > first)
        #expect(runtime.state.password.ctEqSecret(SecretString("ab")))
        let info = try #require(runtime.element(byKey: "pw"))
        #expect(info.secure)
        #expect(info.text != "ab")
    }
}
